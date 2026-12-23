import AppKit
import SwiftUI
import SpaceWalkCore
import SpaceWalkMac

/// Four short steps. Each permission is tried out for real, not just ticked.
struct Onboarding: View {
    @EnvironmentObject var model: Model
    let done: () -> Void
    @Local private var step = 0
    let names = ["Welcome", "Model", "Permissions", "Ready"]

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                ForEach(0..<4) { i in Capsule().fill(i <= step ? Color.listen : Color.primary.opacity(0.12)).frame(width: i == step ? 28 : 14, height: 4) }
            }.padding(.top, 34).accessibilityElement(children: .ignore).accessibilityLabel("Step \(step + 1) of 4, \(names[step])")
            Group { switch step { case 0: welcome; case 1: ScrollView { pick }; case 2: ScrollView { permissions }; default: ready } }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).padding(.horizontal, 44).padding(.top, 24)
            HStack {
                if step > 0 { Button("Back") { step -= 1 } }
                Spacer()
                if step < 3 { Button("Continue") { step += 1 }.keyboardShortcut(.defaultAction).disabled(step == 1 && !hasModel) }
                else { Button("Start") { model.settings.onboarded = true; done() }.keyboardShortcut(.defaultAction).disabled(!model.ready) }
            }.padding(20)
        }
        .onAppear { if model.settings.onboarded { step = 2 } }
    }
    private var hasModel: Bool {
        guard let p = model.settings.profile else { return false }
        return !p.planner.kind.needsKey || Vault.has(p.planner.keyAccount)
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Say it, and watch it happen.").font(.system(size: 28, weight: .semibold))
            Text("Click the menu bar icon once and talk. SpaceWalk starts while you are still speaking, and follows when you change your mind.").font(.title3).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 10) {
                Label("Touch the mouse and it lets go at once.", systemImage: "cursorarrow.motionlines")
                Label("Press Esc twice, or say “stop”, to end what it is doing.", systemImage: "escape")
                Label("It asks before it sends, buys, publishes or deletes anything.", systemImage: "hand.raised")
            }.padding(.top, 8)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var pick: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Which model should do the thinking?").font(.title2.weight(.semibold))
            Text("You use your own key, billed by the provider. You can change this at any time.").foregroundStyle(.secondary)
            ForEach(model.settings.profiles) { p in
                Button { model.settings.active = p.id } label: {
                    HStack {
                        Image(systemName: model.settings.active == p.id ? "largecircle.fill.circle" : "circle").foregroundStyle(Color.listen)
                        VStack(alignment: .leading) { Text(p.name).fontWeight(.medium); Text(note(p)).font(.caption).foregroundStyle(.secondary) }
                        Spacer()
                    }.padding(9).contentShape(Rectangle()).background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(model.settings.active == p.id ? 0.07 : 0.02)))
                }.buttonStyle(.plain).accessibilityAddTraits(model.settings.active == p.id ? .isSelected : [])
            }
            if let i = model.settings.profiles.firstIndex(where: { $0.id == model.settings.active }) {
                EndpointEditor(title: "", hint: "Save the key, then test it.", e: $model.settings.profiles[i].planner).textFieldStyle(.roundedBorder)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private func note(_ p: Profile) -> String {
        switch p.planner.kind {
        case .apple: return AppleModel.problem ?? "Free, private, works offline. Slower and makes more mistakes."
        case .compatible: return "Ollama, LM Studio, vLLM or any compatible address."
        default: return p.planner.model + (p.planner.priceIn.map { String(format: ", $%.2f in and $%.2f out per million tokens", $0, p.planner.priceOut ?? 0) } ?? "")
        }
    }

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Let it see, hear and act").font(.title2.weight(.semibold))
            Text("macOS asks you for each one. Try them here before you rely on them.").foregroundStyle(.secondary)
            ForEach(Permission.needed) { PermissionRow(p: $0).padding(10).background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04))) }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var ready: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(model.ready ? "You’re set." : "One thing is missing.").font(.title.weight(.semibold))
            if !model.ready { Text(model.settings.profile == nil ? "Pick a model." : "Accessibility is needed to act in other apps. Go back one step to allow it.").foregroundStyle(Color.broken) }
            if !Permission.microphone.granted { Label("No microphone, so you will type your requests.", systemImage: "keyboard").foregroundStyle(.secondary) }
            ShortcutRow()
            Toggle("Open at login", isOn: Binding(get: { model.launchesAtLogin }, set: { model.launchesAtLogin = $0 }))
            Text("First try: “Open Notes”. Then: “scroll down”, “a little more”, “stop”.").foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Allow, try, or repair.
struct PermissionRow: View {
    let p: Permission
    @Local private var ok = false
    @Local private var asked = false
    @Local private var result: String?
    @Local private var good = false
    @Local private var level: Float = 0
    @Local private var mic: Microphone?
    private let clock = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Image(systemName: ok ? "checkmark.circle.fill" : "circle.dashed").foregroundStyle(ok ? Color.listen : .secondary).accessibilityLabel(ok ? "Allowed" : "Not allowed")
                Text(p.title).fontWeight(.medium)
                Spacer()
                if ok { Button("Try it") { test() } }
                else if p.refused || asked { Button("Open System Settings") { NSWorkspace.shared.open(p.settingsURL) } }
                else { Button("Allow…") { asked = true; Task { await p.ask(); ok = p.granted } } }
            }
            Text(p.why).font(.caption).foregroundStyle(.secondary)
            if !ok, asked || p.refused { Text(p == .screen ? "Turn SpaceWalk on in the list, then quit and reopen SpaceWalk." : "Turn SpaceWalk on in the list. If it is already on, switch it off and on again.").font(.caption).foregroundStyle(Color.work) }
            if mic != nil { ProgressView(value: Double(level)).accessibilityLabel("Microphone level") }
            if let r = result { Label(r, systemImage: good ? "checkmark" : "exclamationmark.triangle").font(.caption).foregroundStyle(good ? Color.listen : Color.broken) }
        }
        .onAppear { ok = p.granted }
        .onReceive(clock) { _ in ok = p.granted }
        .onDisappear { mic?.stop(); mic = nil }
    }

    private func test() {
        switch p {
        case .accessibility:
            Task {
                let s = await ScreenReader().read()
                good = !s.elements.isEmpty || s.hidden?.contains("private") == true
                result = good ? "Read \(s.elements.count) things in \(s.app)." : "Could not read \(s.app.isEmpty ? "the app behind this window" : s.app). \(s.hidden ?? "")"
            }
        case .screen:
            Task {
                guard let f = ScreenReader.front() else { result = "Open another app first."; good = false; return }
                let s = await ScreenReader().read()
                let i = await Eyes().window(s.windowFrame, pid: f.processIdentifier)
                good = i != nil
                result = i.map { "Saw \(s.app), \($0.width) by \($0.height) pixels." } ?? "macOS gave no picture. Quit and reopen SpaceWalk after allowing it."
            }
        case .microphone, .speech:
            guard mic == nil else { return }
            let m = Microphone()
            var top: Float = 0
            do {
                try m.start { b in let l = Sound.level(b); DispatchQueue.main.async { level = l; top = max(top, l) } }
                mic = m
                result = "Say something."; good = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) { m.stop(); mic = nil; good = top > 0.06; result = good ? "I can hear you." : "No sound arrived. Check the input device in System Settings › Sound." }
            } catch { good = false; result = (error as? ProviderFailure)?.description ?? error.localizedDescription }
        }
    }
}
