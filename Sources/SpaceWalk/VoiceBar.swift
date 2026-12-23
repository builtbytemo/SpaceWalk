import SwiftUI
import AppKit

/// System glass supplies the edge, shadow and refraction. Only the neutral
/// scrim is drawn here, so the foreground stays white over a light window.
struct VoiceSurface<S: InsettableShape>: View {
    let shape: S
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        if opaque {
            shape.fill(Color(white: 0.28))
        } else if #available(macOS 26, *) {
            ZStack {
                Color.clear.glassEffect(.clear, in: shape)
                shape.fill(.black.opacity(contrast == .increased ? 0.68 : 0.285))
                shape.strokeBorder(.white.opacity(0.18), lineWidth: 0.5)
            }
        } else {
            ZStack {
                Backdrop()
                Color.black.opacity(contrast == .increased ? 0.68 : 0.30)
            }.clipShape(shape)
        }
    }

    private struct Backdrop: NSViewRepresentable {
        func makeNSView(context: Context) -> NSVisualEffectView {
            let blur = NSVisualEffectView()
            blur.blendingMode = .behindWindow
            blur.material = .underWindowBackground
            blur.state = .active
            return blur
        }
        func updateNSView(_ view: NSVisualEffectView, context: Context) {}
    }
}

/// Four identical marks at rest. Respond only to measured audio, never a timer.
struct VoiceLevel: View {
    var level: Float
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        let amount = still ? 0 : CGFloat(min(1, max(0, level - 0.02)))
        HStack(spacing: 2.5) {
            ForEach(0..<4, id: \.self) { i in
                Capsule().fill(.white.opacity(0.86))
                    .frame(width: 1.5, height: 3 + amount * [6, 12, 10, 5][i])
            }
        }.animation(still ? nil : .easeOut(duration: 0.09), value: amount)
            .accessibilityHidden(true)
    }
}

struct VoiceBar: View {
    enum Microphone { case live, muted, unavailable }
    let caption: String
    var liveTranscript = false
    let mic: Microphone
    let level: Float
    let canType: Bool
    let stoppingTask: Bool
    let paused: Bool
    @Binding var typing: Bool
    @Binding var draft: String
    let mute: () -> Void
    let submit: () -> Void
    let resume: () -> Void
    let stop: () -> Void
    @FocusState private var editing: Bool

    static let size = CGSize(width: 241, height: 36)

    private var hasText: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        HStack(spacing: 0) {
            if typing && canType {
                TextField("", text: $draft, prompt: Text("Type a request").foregroundColor(.white.opacity(0.8)))
                    .accessibilityLabel("Request").textFieldStyle(.plain)
                    .focused($editing).onAppear { editing = true }
                    .onSubmit(submit).onExitCommand { typing = false }
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                prompt
            }
            if paused && !typing {
                Button(action: resume) {
                    Image(systemName: "play.fill").font(.system(size: 12))
                        .frame(width: 26, height: 36).contentShape(Rectangle())
                }.help("Resume task").accessibilityLabel("Resume task")
            }
            if mic != .unavailable {
                Button(action: mute) {
                    ZStack {
                        if mic == .muted {
                            Image(systemName: "mic.slash.fill").font(.system(size: 12))
                        } else {
                            VoiceLevel(level: level).offset(x: -0.5)
                        }
                    }.frame(width: 30, height: 36).contentShape(Rectangle())
                }.help(mic == .muted ? "Unmute microphone" : "Mute microphone")
                    .accessibilityLabel(mic == .muted ? "Unmute microphone" : "Microphone on, mute")
                    .keyboardShortcut("d")
            }
            if typing && hasText {
                Button(action: submit) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 24)).frame(width: 30, height: 36).contentShape(Rectangle())
                }.accessibilityLabel("Send request").help("Send request (Return)")
            }
            if !typing || stoppingTask || !hasText {
                let closeEditor = typing && !stoppingTask && canType
                let label = closeEditor ? "Close text field" : stoppingTask ? "Stop task (Esc twice)" : "End session"
                Button {
                    if closeEditor { typing = false } else { stop() }
                } label: {
                    ZStack {
                        if closeEditor {
                            Image(systemName: "xmark").font(.system(size: 12, weight: .semibold))
                        } else {
                            StopDisc()
                        }
                    }.frame(width: 30, height: 36).contentShape(Rectangle())
                }.accessibilityLabel(label).help(label)
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white).tint(.white)
        .font(.system(size: 13, weight: .semibold))
        .padding(.leading, 14.5).padding(.trailing, 3.5)
        .frame(width: Self.size.width, height: Self.size.height)
        .background(VoiceSurface(shape: Capsule()).allowsHitTesting(false))
        .contentShape(Capsule())
    }

    private var prompt: some View {
        Button { typing = true } label: {
            Text(caption).tracking(-0.08).lineLimit(1).truncationMode(liveTranscript ? .head : .tail)
                .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                .contentShape(Rectangle())
        }.disabled(!canType)
            .accessibilityHint("Type a request")
            .help(liveTranscript || caption.count > 23 ? caption : "Click to type. Right-click for more controls.")
            .modifier(DraggablePrompt())
    }

    private struct DraggablePrompt: ViewModifier {
        @ViewBuilder func body(content: Content) -> some View {
            if #available(macOS 15, *) {
                content.simultaneousGesture(WindowDragGesture())
            } else { content }
        }
    }
}

/// The cutout shows the same material as the surrounding bar.
struct StopDisc: View {
    var body: some View {
        Circle().fill(.white)
            .overlay(RoundedRectangle(cornerRadius: 2, style: .continuous)
                .frame(width: 9, height: 9).blendMode(.destinationOut))
            .compositingGroup().frame(width: 24, height: 24)
    }
}
