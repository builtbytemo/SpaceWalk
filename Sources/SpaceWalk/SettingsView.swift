import AppKit
import FreefallCore
import SwiftUI
import SpaceWalkCore
import SpaceWalkMac

struct SettingsView: View {
    @EnvironmentObject var model: Model
    @Local var tab: String
    var body: some View {
        TabView(selection: $tab) {
            ModelsPage().tabItem { Label("Models", systemImage: "cpu") }.tag("models")
            BehaviourPage().tabItem { Label("Behaviour", systemImage: "slider.horizontal.3") }.tag("behaviour")
            PrivacyPage().tabItem { Label("Privacy", systemImage: "hand.raised") }.tag("privacy")
            GeneralPage().tabItem { Label("General", systemImage: "gearshape") }.tag("general")
        }
        .padding(16)
    }
}

// MARK: - Models

struct ModelsPage: View {
    @EnvironmentObject var model: Model
    @Local private var id = ""
    var index: Int? { model.settings.profiles.firstIndex { $0.id == id } }
    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                List(selection: $id) {
                    ForEach(model.settings.profiles) { p in
                        HStack {
                            Image(systemName: p.id == model.settings.active ? "checkmark.circle.fill" : "circle").foregroundStyle(p.id == model.settings.active ? Color.listen : .secondary)
                                .accessibilityLabel(p.id == model.settings.active ? "In use" : "Not in use")
                            Text(p.name)
                        }.tag(p.id)
                    }
                }.frame(width: 180)
                HStack {
                    Button { let p = Profile(id: UUID().uuidString, name: "New profile", planner: Endpoint(.compatible)); model.settings.profiles.append(p); id = p.id } label: { Image(systemName: "plus") }.accessibilityLabel("Add a profile")
                    Button { model.settings.profiles.removeAll { $0.id == id }; if model.settings.active == id { model.settings.active = "" }; id = model.settings.profiles.first?.id ?? "" } label: { Image(systemName: "minus") }.disabled(index == nil).accessibilityLabel("Remove this profile")
                }
            }
            if let i = index {
                ScrollView { ProfileEditor(p: Binding(get: { model.settings.profiles.indices.contains(i) ? model.settings.profiles[i] : Profile.defaults[0] }, set: { if model.settings.profiles.indices.contains(i) { model.settings.profiles[i] = $0 } })).padding(.trailing, 8) }
            } else { Text("Pick a profile.").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .onAppear { if id.isEmpty { id = model.settings.active.isEmpty ? model.settings.profiles.first?.id ?? "" : model.settings.active } }
    }
}

struct ProfileEditor: View {
    @EnvironmentObject var model: Model
    @Binding var p: Profile
    @Local private var more = false
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                TextField("Name", text: $p.name).font(.title3).textFieldStyle(.plain)
                Spacer()
                if model.settings.active == p.id { Label("In use", systemImage: "checkmark").foregroundStyle(Color.listen) } else { Button("Use this profile") { model.settings.active = p.id } }
            }
            EndpointEditor(profile: p.id, title: "Planning", hint: "Decides every step. A fast model feels best here.", e: $p.planner)
            Toggle("Local only: refuse to start if anything would leave this Mac", isOn: $p.localOnly)
            if let l = p.leak() { Label("\(l) is not on this Mac, so this profile will not start.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Color.broken) }
            DisclosureGroup("Speech, second models and fallback", isExpanded: $more) {
                VStack(alignment: .leading, spacing: 14) {
                    Picker("Speech to text", selection: $p.speechIn) { ForEach(SpeechIn.allCases, id: \.self) { Text($0.title).tag($0) } }
                    if p.speechIn == .apple { AppleSpeechRow() }
                    if p.speechIn == .openaiLive {
                        TextField("Model", text: $p.speechInModel, prompt: Text("gpt-live-transcribe"))
                        if p.speechInModel.isEmpty || p.speechInModel == "gpt-live-transcribe" {
                            Picker("Spoken language", selection: $p.speechLanguage) {
                                Text("Automatic").tag(String?.none)
                                Text("English").tag(String?.some("en"))
                            }
                        }
                        KeyField(account: "openai", title: "OpenAI")
                    }
                    if p.speechIn == .compatible { TextField("Base URL", text: $p.speechInURL, prompt: Text("http://127.0.0.1:8000/v1")); TextField("Model", text: $p.speechInModel, prompt: Text("whisper-1")); KeyField(account: Endpoint(.compatible, baseURL: p.speechInURL).account(in: p.id), title: "Transcription", optional: true) }
                    Picker("Spoken replies", selection: $p.speechOut) { ForEach(SpeechOut.allCases, id: \.self) { Text($0.title).tag($0) } }
                    Optional_("Harder steps", "Takes over after a step fails twice.", $p.strong, Endpoint(p.planner.kind))
                    Optional_("Finding targets in pictures", "For planners that can’t see.", $p.vision, Endpoint(.gemini))
                    Optional_("Checking results", "A second look before “done”. Slower, safer.", $p.verifier, Endpoint(p.planner.kind))
                    Optional_("Fallback", "Used only if the planner fails for good, and always announced.", $p.fallback, Endpoint(.openrouter))
                    Optional_("Live session", "One open connection that hears you directly. OpenAI Realtime or Gemini Live.", $p.live, { var e = Endpoint(.openai, model: "gpt-realtime-2.1"); e.priceIn = 4; e.priceOut = 24; return e }())
                }.padding(.top, 8)
            }
            GroupBox("Who receives what") {
                Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 4) { ForEach(p.flows, id: \.what) { f in GridRow { Text(f.what).foregroundStyle(.secondary); Text(f.to) } } }.frame(maxWidth: .infinity, alignment: .leading).padding(4)
            }
        }.textFieldStyle(.roundedBorder)
    }
    func Optional_(_ t: String, _ hint: String, _ e: Binding<Endpoint?>, _ fresh: Endpoint) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(t, isOn: Binding(get: { e.wrappedValue != nil }, set: { e.wrappedValue = $0 ? fresh : nil }))
            if e.wrappedValue != nil { EndpointEditor(profile: p.id, title: "", hint: hint, e: Binding(get: { e.wrappedValue ?? fresh }, set: { e.wrappedValue = $0 })).padding(.leading, 18) } else { Text(hint).font(.caption).foregroundStyle(.secondary).padding(.leading, 20) }
        }
    }
}

struct AppleSpeechRow: View {
    @Local private var state: Bool?
    @Local private var busy = false
    @Local private var error: String?
    var body: some View {
        HStack {
            if #available(macOS 26.0, *) {
                switch state {
                case nil: ProgressView().controlSize(.small)
                case true?: Label("Your language is ready on this Mac.", systemImage: "checkmark.circle")
                default:
                    Text(error ?? "The speech model for your language needs a one-time download from Apple.")
                    Button(busy ? "Downloading…" : "Download") { busy = true; Task { do { try await DictationEars.install() } catch { self.error = error.localizedDescription }; state = await DictationEars.installed(); busy = false } }.disabled(busy)
                }
            } else { Text("Uses Speech Recognition on this Mac.") }
        }
        .font(.callout).foregroundStyle(.secondary)
        .task { if #available(macOS 26.0, *) { state = await DictationEars.installed() } }
    }
}

struct EndpointEditor: View {
    @EnvironmentObject var model: Model
    let profile: String
    let title: String, hint: String
    @Binding var e: Endpoint
    @Local private var testing = false
    var id: String { "\(profile)|\(e.kind.rawValue)|\(e.baseURL)|\(e.model)|\(e.effort)|\(e.vision)|\(model.keyRevision)" }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !title.isEmpty { Text(title).font(.headline) }
            Text(hint).font(.caption).foregroundStyle(.secondary)
            Picker("Provider", selection: Binding(get: { e.kind }, set: { e = Endpoint($0) })) { ForEach(ProviderKind.allCases) { Text($0.title).tag($0) } }
            if e.kind != .apple {
                TextField("Model ID", text: $e.model)
                TextField("Base URL", text: $e.baseURL)
                HStack {
                    TextField("Reasoning effort", text: $e.effort, prompt: Text("fastest"))
                    Toggle("Sees pictures", isOn: $e.vision)
                }
                HStack {
                    TextField("$ per million in", value: $e.priceIn, format: .number)
                    TextField("$ per million out", value: $e.priceOut, format: .number)
                }
                KeyField(account: e.account(in: profile), title: e.kind.title, optional: !e.kind.needsKey)
                if !e.transportOK { Label("Use https. Plain http is only allowed for this Mac.", systemImage: "lock.open").foregroundStyle(Color.broken) }
            } else if let why = AppleModel.problem { Label(why, systemImage: "exclamationmark.triangle").foregroundStyle(Color.broken) }
            HStack(spacing: 10) {
                Button(testing ? "Testing…" : "Test connection") { test() }.disabled(testing)
                if let c = model.probes[id] { ProbeView(c: c) }
            }
        }
    }
    private func test() {
        testing = true
        let e = e, id = id
        Task { model.probes[id] = await Probe.run(Models.make(e, profile: profile), card: Card.jpeg()); testing = false }
    }
}

struct ProbeView: View {
    let c: Capabilities
    var body: some View {
        if let e = c.error { Label(e, systemImage: "xmark.octagon.fill").foregroundStyle(Color.broken).font(.callout) } else {
            HStack(spacing: 12) {
                mark("Actions", c.actions); mark("Streaming", c.streaming); mark("Pictures", c.vision); mark("Interrupt", c.interruption)
                if let t = c.firstTokenMs { Text("\(Int(t)) ms to first word").foregroundStyle(.secondary) }
            }.font(.caption)
        }
    }
    func mark(_ t: String, _ s: Capabilities.Support) -> some View {
        let (icon, color, w): (String, Color, String) = s == .works ? ("checkmark.circle.fill", .listen, "works") : s == .fallback ? ("arrow.triangle.branch", .work, "fallback") : s == .untested ? ("questionmark.circle", .secondary, "untested") : ("xmark.circle.fill", .broken, "unavailable")
        return Label("\(t): \(w)", systemImage: icon).foregroundStyle(color).fixedSize()
    }
}

enum Card {
    /// A picture of one word, to find out whether a model can really see.
    static func jpeg() -> Data? {
        let i = NSImage(size: .init(width: 320, height: 120), flipped: false) { r in
            NSColor.white.setFill(); r.fill()
            ("SEVEN" as NSString).draw(at: .init(x: 50, y: 30), withAttributes: [.font: NSFont.boldSystemFont(ofSize: 56), .foregroundColor: NSColor.black])
            return true
        }
        return i.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?.representation(using: .jpeg, properties: [.compressionFactor: 0.8])
    }
}

/// A key goes in and is never shown again.
struct KeyField: View {
    @EnvironmentObject var model: Model
    let account: String, title: String
    var optional = false
    @Local private var text = ""
    @Local private var saved = false
    @Local private var problem: String?
    @Local private var old = false
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
        HStack {
            if saved {
                Label("Key saved in Keychain", systemImage: "key.fill").foregroundStyle(Color.listen)
                Button("Remove") { guard Vault.delete(account) else { problem = "Keychain could not remove the key."; return }
                    problem = nil; saved = false; model.credentialsChanged() }
            } else {
                SecureField("\(title) API key\(optional ? " (if the server needs one)" : "")", text: $text).onSubmit(save)
                Button("Save", action: save).disabled(text.isEmpty)
            }
            if let problem { Text(problem).foregroundStyle(Color.broken).font(.caption) }
        }
            if old, !saved {
                HStack {
                    Text("An older SpaceWalk saved a key here that only it can open. Paste your key once more, or bring the old one over: macOS asks for your Mac password this one time, and not after later updates.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button("Bring it over") { if Vault.bringOver(account) { problem = nil; model.credentialsChanged() } else { problem = "macOS did not release it." }; look(account) }
                }
            }
        }
        .onAppear { look(account) }
        .onChange(of: account) { _, a in look(a); text = "" }
    }
    private func look(_ a: String) { saved = Vault.has(a); old = Vault.hasOld(a) }
    private func save() { if Vault.save(text, for: account) { saved = true; problem = nil; model.credentialsChanged() } else { problem = "Keychain refused to save it." }; text = "" }
}

// MARK: - Behaviour, privacy, general

struct BehaviourPage: View {
    @EnvironmentObject var model: Model
    let kinds = ["Email", "Web", "Notes", "Calendar", "Messages", "Music"]
    var body: some View {
        Form {
            Section {
                Picker("Action speed", selection: $model.settings.speed) { ForEach(Speed.allCases, id: \.self) { Text($0.title).tag($0) } }.pickerStyle(.segmented)
                Text("How long to rest between steps, so you can follow. It does not change the model or how fast it answers.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Always do it my way") {
                TextEditor(text: $model.settings.instructions).font(.body).frame(height: 70).accessibilityLabel("Custom instructions")
                Text("For example: “Write in British English. Never use my work calendar.”").font(.caption).foregroundStyle(.secondary)
            }
            Section("Preferred apps") { ForEach(kinds, id: \.self) { k in TextField(k, text: Binding(get: { model.settings.preferredApps[k] ?? "" }, set: { model.settings.preferredApps[k] = $0 }), prompt: Text("Ask or decide")) } }
            Section("Web search") { TextField("Address, with %s for the words", text: $model.settings.searchURL) }
            Section("Drawings") {
                HStack {
                    ForEach(["", "C53030", "2B6CB0", "2F855A", "000000"], id: \.self) { h in
                        Button { model.settings.overlayHue = h; model.settings.overlayText = "FFFFFF" } label: { Circle().fill(h.isEmpty ? Color.ask : Color(hex: h)).frame(width: 20, height: 20).overlay(Circle().stroke(model.settings.overlayHue == h ? Color.primary : .clear, lineWidth: 2).padding(-3)) }
                            .buttonStyle(.plain).accessibilityLabel(["": "Pink", "C53030": "Red", "2B6CB0": "Blue", "2F855A": "Green", "000000": "Black"][h]!)
                    }
                    Spacer()
                    Toggle("Dark text", isOn: Binding(get: { model.settings.overlayText == "000000" }, set: { model.settings.overlayText = $0 ? "000000" : "FFFFFF" }))
                }
            }
        }.formStyle(.grouped)
    }
}

struct PrivacyPage: View {
    @EnvironmentObject var model: Model
    @Local private var add = ""
    var body: some View {
        Form {
            Section("Permissions") { ForEach(Permission.needed) { PermissionRow(p: $0) } }
            Section("Private apps") {
                Text("Never read, never captured, never sent.").font(.caption).foregroundStyle(.secondary)
                ForEach(model.settings.privateApps.filter { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }, id: \.self) { a in
                    HStack { Text(name(a)); Spacer(); Button("Remove") { model.settings.privateApps.removeAll { $0 == a } } }
                }
                Text("Also covered if you install them: other password managers and the like.").font(.caption).foregroundStyle(.secondary)
                Menu("Add a running app") { ForEach(NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && $0.bundleIdentifier != nil }, id: \.processIdentifier) { a in Button(a.localizedName ?? "") { if let b = a.bundleIdentifier, !model.settings.privateApps.contains(b) { model.settings.privateApps.append(b) } } } }
            }
            Section("What is kept") {
                Text("Sound, pictures and transcripts stay in memory and are gone when the session ends. Nothing is logged to disk. Keys are in your Keychain. Password fields are blacked out and never read.").font(.callout)
            }
        }.formStyle(.grouped)
    }
    func name(_ b: String) -> String { NSWorkspace.shared.urlForApplication(withBundleIdentifier: b)?.deletingPathExtension().lastPathComponent ?? b }
}

struct GeneralPage: View {
    @EnvironmentObject var model: Model
    var body: some View {
        Form {
            Section {
                ShortcutRow()
                Toggle("Open at login", isOn: Binding(get: { model.launchesAtLogin }, set: { model.launchesAtLogin = $0 }))
            }
            Section("Use so far") {
                LabeledContent("Tokens", value: model.totalTokens.formatted())
                LabeledContent("Cost, where the price is known", value: String(format: "$%.4f", model.totalUSD))
                Button("Reset") { model.totalUSD = 0; model.totalTokens = 0; UserDefaults.standard.removeObject(forKey: "totalUSD"); UserDefaults.standard.removeObject(forKey: "totalTokens") }
            }
            Section("About") {
                LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev")
                Text("Includes parts of Freefall, © its authors, MIT licence. Not affiliated with OpenAI or Skydive.").font(.caption).foregroundStyle(.secondary)
            }
        }.formStyle(.grouped)
    }
}

struct ShortcutRow: View {
    @EnvironmentObject var model: Model
    @Local private var recording = false
    @Local private var monitor: Any?
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent("Start or collapse SpaceWalk") {
                Button(recording ? "Press the keys…" : model.settings.shortcut.display) { recording ? stop() : start() }.accessibilityLabel("Shortcut, now \(model.settings.shortcut.words). Click to change.")
            }
            Text(recording ? "Press a new shortcut or Esc to cancel." : "Press once to start. Press again to collapse or expand the widget. Your session stays active, including the mic if it’s on.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let p = model.shortcutProblem { Text(p).font(.caption).foregroundStyle(Color.broken) }
        }.onDisappear(perform: stop)
    }
    private func start() {
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            var m: Set<Shortcut.Modifier> = []
            if e.modifierFlags.contains(.command) { m.insert(.cmd) }; if e.modifierFlags.contains(.option) { m.insert(.option) }
            if e.modifierFlags.contains(.control) { m.insert(.control) }; if e.modifierFlags.contains(.shift) { m.insert(.shift) }
            if e.keyCode != 53 { model.setShortcut(Shortcut(keyCode: e.keyCode, modifiers: m)) }
            stop()
            return nil
        }
    }
    private func stop() { recording = false; if let m = monitor { NSEvent.removeMonitor(m) }; monitor = nil }
}
