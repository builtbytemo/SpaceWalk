import AVFoundation
import SpaceWalkCore

/// Optional spoken replies. Any sound from the user cuts them off.
@MainActor
public final class Voice: NSObject, AVAudioPlayerDelegate {
    private let synth = AVSpeechSynthesizer()
    private var player: AVAudioPlayer?
    private var fetch: Task<Void, Never>?
    public var mode = SpeechOut.off
    public var openaiKey: String?
    public var onFailure: ((String) -> Void)?
    public private(set) var saying = ""

    public func say(_ t: String) {
        hush()
        saying = t
        switch mode {
        case .off: saying = ""
        case .apple:
            let u = AVSpeechUtterance(string: t)
            u.voice = AVSpeechSynthesisVoice(language: AVSpeechSynthesisVoice.currentLanguageCode())
            synth.speak(u)
        case .openai:
            guard let key = openaiKey else { saying = ""; onFailure?("OpenAI voice needs a key."); return }
            fetch = Task {
                defer {
                    if !Task.isCancelled {
                        fetch = nil
                        if player == nil { saying = ""; onFailure?("OpenAI voice failed. The reply is on screen.") }
                    }
                }
                var r = URLRequest(url: URL(string: "https://api.openai.com/v1/audio/speech")!)
                r.httpMethod = "POST"
                r.timeoutInterval = 15
                r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
                r.setValue("application/json", forHTTPHeaderField: "Content-Type")
                r.httpBody = try? JSONSerialization.data(withJSONObject: ["model": "gpt-4o-mini-tts", "voice": "marin", "input": t, "response_format": "mp3"])
                guard let (d, res) = try? await HTTPPlanner.privateSession().data(for: r), !Task.isCancelled else { return }
                guard (res as? HTTPURLResponse)?.statusCode == 200, let p = try? AVAudioPlayer(data: d) else { return }
                if p.play() { player = p }
            }
        }
    }
    public var isSpeaking: Bool { synth.isSpeaking || player?.isPlaying == true || (fetch != nil && !saying.isEmpty && player == nil && mode == .openai) }
    public func hush() {
        fetch?.cancel(); fetch = nil
        synth.stopSpeaking(at: .immediate)
        player?.stop(); player = nil
        saying = ""
    }
    /// The microphone can pick up our own voice. Words that are only an echo are not the user's.
    public func isEcho(_ heard: String) -> Bool {
        guard isSpeaking, !saying.isEmpty else { return false }
        func f(_ s: String) -> [String] { ScreenState.fold(s).split { !$0.isLetter && !$0.isNumber }.map(String.init) }
        let said = Set(f(saying)), h = f(heard)
        return !h.isEmpty && Double(h.filter(said.contains).count) / Double(h.count) > 0.7
    }
}
