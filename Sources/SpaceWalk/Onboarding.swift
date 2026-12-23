import Combine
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

    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(nsImage: Comet.image("")).foregroundStyle(Color.listen)
                Text("SpaceWalk").font(.headline)
                Spacer()
                Text("\(step + 1) of 4").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                HStack(spacing: 4) {
                    ForEach(0..<4) { i in
                        Capsule().fill(i <= step ? Color.listen : Color.primary.opacity(0.12))
                            .frame(width: 18, height: 4)
                    }
                }.accessibilityHidden(true)
            }.padding(.top, 32).padding(.bottom, 22)
            ScrollViewReader { proxy in
                ScrollView {
                    Group { switch step { case 0: welcome; case 1: pick; case 2: permissions; default: ready } }
                        .padding(.horizontal, 2).padding(.bottom, 8)
                }.id(step)
                .onChange(of: model.settings.active) { _, _ in
                    guard step == 1 else { return }
                    DispatchQueue.main.async {
                        withAnimation(still ? nil : .easeOut(duration: 0.22)) {
                            proxy.scrollTo("connection", anchor: .bottom)
                        }
                    }
                }
            }
            Divider().padding(.vertical, 14)
            HStack {
                if step > 0 { Button { step -= 1 } label: { Label("Back", systemImage: "chevron.left") }.buttonStyle(.plain) }
                Spacer()
                Button {
                    if step < 3 { step += 1 }
                    else { model.settings.onboarded = true; done() }
                } label: {
                    HStack { Text(step == 3 ? "Start SpaceWalk" : "Continue"); Image(systemName: "arrow.right") }
                        .font(.headline).foregroundStyle(Color(0xffffff, 0x052622))
                        .padding(.horizontal, 18).frame(height: 36).background(Color.listen, in: Capsule())
                }.buttonStyle(.plain).keyboardShortcut(.defaultAction)
                    .disabled((step == 1 && !hasModel) || (step == 3 && !model.ready))
            }.padding(.bottom, 20)
        }.padding(.horizontal, 32)
        .background(LinearGradient(colors: [Color.listen.opacity(0.09), .clear], startPoint: .topTrailing, endPoint: .center))
        .animation(still ? nil : .easeOut(duration: 0.16), value: step)
        .onAppear { if model.settings.onboarded { step = model.hasKey ? 2 : 1 } }
    }

    private func heading(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 26, weight: .bold))
            Text(detail).font(.system(size: 14)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.padding(.bottom, 4)
    }

    private var surface: some View {
        RoundedRectangle(cornerRadius: 14).fill(Color.primary.opacity(0.045))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.primary.opacity(0.08)))
    }

    private var hasModel: Bool {
        model.hasKey
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 18) {
            ZStack {
                LinearGradient(colors: [Color(hex: "101831"), Color(hex: "125455")], startPoint: .bottomLeading, endPoint: .topTrailing)
                ForEach(0..<4) { i in
                    Ellipse().stroke(.white.opacity(0.21 - Double(i) * 0.04), lineWidth: 1)
                        .frame(width: CGFloat(200 + 82*i), height: CGFloat(68 + 24*i)).rotationEffect(.degrees(-16))
                }
                ForEach(0..<48) { i in
                    Circle().fill(.white.opacity(i % 3 == 0 ? 0.8 : 0.35)).frame(width: i % 5 == 0 ? 3 : 1.5)
                        .offset(x: CGFloat(i*137 % 532 - 266), y: CGFloat(i*i*13 % 126 - 63))
                }
                Image(nsImage: Comet.image("")).resizable().frame(width: 51, height: 48)
                    .foregroundStyle(.white).shadow(color: .mint, radius: 16)
            }.frame(height: 126).clipShape(RoundedRectangle(cornerRadius: 18)).accessibilityHidden(true)
            heading("Your Mac, by voice.", "Click the comet in your menu bar and start talking. SpaceWalk can act while you speak, even as you change your mind.")
            VStack(alignment: .leading, spacing: 15) {
                Label("Move your mouse to take control.", systemImage: "cursorarrow.motionlines")
                Label("Press Esc twice or say “stop” to cancel a task.", systemImage: "escape")
                Label("Review sends, purchases, posts and deletions before they happen.", systemImage: "hand.raised")
            }.font(.system(size: 13, weight: .medium)).tint(.listen).padding(.top, 4)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var pick: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading("Choose a model", "Use your own API key or run locally. You can switch later in Settings.")
            ForEach(model.settings.profiles) { p in
                Button { model.settings.active = p.id } label: {
                    HStack {
                        Image(systemName: model.settings.active == p.id ? "checkmark.circle.fill" : "circle").foregroundStyle(Color.listen)
                        VStack(alignment: .leading) { Text(p.name).fontWeight(.medium); Text(note(p)).font(.caption).foregroundStyle(.secondary) }
                        Spacer()
                    }.padding(10).contentShape(Rectangle()).background(surface)
                        .background(Color.listen.opacity(model.settings.active == p.id ? 0.10 : 0), in: RoundedRectangle(cornerRadius: 14))
                        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(model.settings.active == p.id ? Color.listen : .clear))
                }.buttonStyle(.plain).accessibilityAddTraits(model.settings.active == p.id ? .isSelected : [])
            }
            if let i = model.settings.profiles.firstIndex(where: { $0.id == model.settings.active }) {
                EndpointEditor(profile: model.settings.profiles[i].id, title: "", hint: hasModel ? "Check that your model responds." : "Save your API key below to continue.", e: $model.settings.profiles[i].planner).textFieldStyle(.roundedBorder).padding(14).background(surface).id("connection")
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
            heading("Choose what to allow", "Accessibility lets SpaceWalk act. You can type without a microphone.")
            if model.settings.onboarded, !Permission.accessibility.granted {
                Label("Already on in System Settings, but not here? That entry belongs to an older copy of SpaceWalk. Click Allow and SpaceWalk replaces it.", systemImage: "arrow.triangle.2.circlepath")
                    .font(.callout).foregroundStyle(Color.work).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Permission.needed) { PermissionRow(p: $0).padding(14).background(surface) }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var ready: some View {
        VStack(alignment: .leading, spacing: 14) {
            heading(model.ready ? "You’re ready to go" : "Finish setup", "Use the comet in your menu bar or the shortcut below from any app.")
            if !model.ready { Text(!model.hasKey ? "Go back to Model and pick one, with its key." : "Accessibility is needed to act in other apps. Go back one step to allow it.").foregroundStyle(Color.broken) }
            if !Permission.microphone.granted { Label("No microphone, so you will type your requests.", systemImage: "keyboard").foregroundStyle(.secondary) }
            VStack(alignment: .leading, spacing: 12) {
                ShortcutRow()
                Divider()
                Label("Press Esc twice to stop a task. Right-click the widget and choose End Session to disconnect.", systemImage: "stop.circle")
            }.padding(16).background(surface)
            Toggle("Open at login", isOn: Binding(get: { model.launchesAtLogin }, set: { model.launchesAtLogin = $0 }))
                .toggleStyle(.switch)
            Label("Try “Open Notes” and then “Start a new note.”", systemImage: "text.bubble")
                .foregroundStyle(Color.listen).padding(.top, 12)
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
                else if p.refused || asked {
                    Button("Open System Settings") { NSWorkspace.shared.open(p.settingsURL) }
                    if p == .screen { Button("Reopen SpaceWalk") { AppDelegate.reopen() } }
                }
                else { Button("Allow…") { asked = true; Task { await p.ask(); ok = p.granted } } }
            }
            Text(p.why).font(.caption).foregroundStyle(.secondary)
            if !ok, asked || p.refused { Text(p == .screen ? "Turn SpaceWalk on in the list, then click Reopen SpaceWalk." : "Turn SpaceWalk on in the list. This page notices by itself.").font(.caption).foregroundStyle(Color.work) }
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
                try m.start { [weak m] b in let l = Sound.level(b); DispatchQueue.main.async { guard let m, mic === m else { return }; level = l; top = max(top, l) } }
                mic = m
                result = "Say something."; good = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) { guard mic === m else { return }; m.stop(); mic = nil; good = top > 0.06; result = good ? "I can hear you." : "No sound arrived. Check the input device in System Settings › Sound." }
            } catch { good = false; result = (error as? ProviderFailure)?.description ?? error.localizedDescription }
        }
    }
}
