import Foundation
import Testing
@testable import SpaceWalkCore

/// Reported on 23 December 2026: "open WhatsApp" opened WhatsApp and then Safari, which nobody had asked for.
@MainActor @Suite(.serialized) struct ExtraActionTests {
    @Test func dismissMissionControlWithoutAdvice() async {
        for phrase in ["Close Mission Control.", "close machine control", "please exit Mission Control"] {
            let r = Rig { _, _ in [Self.safari] }
            r.engine.hear(phrase, final: true)
            await r.quiet(1400)
            #expect(r.world.performed == ["Press escape"])
            #expect(r.planner.asked.isEmpty)
        }
        for phrase in ["how do i close mission control", "tell me how to close machine control", "close mission control settings"] {
            #expect(Grammar.match(phrase, ListenContext()) == nil)
        }
    }

    static let safari = #"{"do":"open_app","name":"Safari"}"#

    @Test func openingOneAppEndsThereHoweverTheModelGoesOn() async {
        // It never says done, and copies the example it was shown.
        let r = Rig { _, n in n == 1 ? [#"{"do":"open_app","name":"WhatsApp"}"#] : [Self.safari] }
        await r.speak("open what's app for me")
        await r.quiet(1500)
        await r.until { !r.finished.isEmpty }
        await r.breathe(100)
        #expect(r.world.performed == ["Open WhatsApp"])
        #expect(r.finished.first?.0 == true)
    }
    @Test func extraStepInTheSameAnswerIsDropped() async {
        let r = Rig { _, _ in [#"{"do":"open_app","name":"WhatsApp"}"#, Self.safari, #"{"do":"done","say":"ok"}"#] }
        await r.speak("could you get WhatsApp open for me")
        await r.quiet(1500)
        await r.until { !r.finished.isEmpty }
        #expect(r.world.performed == ["Open WhatsApp"])
    }
    @Test func aProofThatNamesTheAppIsBelieved() async {
        let r = Rig { _, n in n < 3 ? [#"{"do":"open_app","name":"Mail"}"#, #"{"do":"done","say":"Mail is open.","expect":"Mail"}"#] : [Self.safari] }
        await r.speak("bring my mail to the front")
        await r.quiet(1500)
        await r.until { !r.finished.isEmpty }
        #expect(r.world.performed == ["Open Mail"])
        #expect(r.finished.first?.0 == true)
    }
    @Test func aStrayWordAfterACommandIsNotARequest() async {
        for tail in ["um", "please", "okay thanks", "thank you"] {
            let r = Rig { _, _ in [Self.safari, #"{"do":"done","say":"ok"}"#] }
            await r.speak("open notes and \(tail)")
            await r.quiet(1500)
            await r.breathe(100)
            #expect(r.world.performed == ["Open Notes"], "after “\(tail)”")
            #expect(r.planner.asked.isEmpty)
        }
    }
    @Test func thePlannerKnowsWhatWasAlreadyOpened() async {
        let r = Rig { u, _ in u.contains("(finished)") ? [Self.safari, #"{"do":"done","say":"ok"}"#] : [#"{"do":"listen"}"#] }
        await r.speak("open notes and write down buy milk")
        await r.quiet(1500)
        await r.until { !r.finished.isEmpty }
        #expect(r.planner.asked.last?.contains("Open Notes") == true)
        #expect(!r.world.performed.contains("Open Safari"))
    }
    @Test func laterTurnsDoNotInheritOldLocalSteps() async {
        let r = Rig { _, _ in [#"{"do":"done","say":"ok"}"#] }
        await r.speak("open notes")
        await r.quiet(1500)
        r.transcript = ""; r.engine.cumulative = false
        await r.speak("what is on my screen right now")
        await r.quiet(1500)
        await r.until { !r.finished.isEmpty }
        #expect(r.planner.asked.last?.contains("ALREADY DONE") == false)
    }
    @Test func appsTheWorkNeedsStillOpen() async {
        let r = Rig { u, _ in
            if !u.contains("Open Mail") { return [#"{"do":"open_app","name":"Mail"}"#, #"{"do":"look"}"#] }
            if !u.contains("Open Calendar") { return [#"{"do":"open_app","name":"Calendar"}"#, #"{"do":"look"}"#] }
            return [#"{"do":"done","say":"Both are ready."}"#]
        }
        await r.speak("find the email from Ann and schedule the meeting she asks for")
        await r.quiet(1500)
        await r.until { !r.finished.isEmpty }
        #expect(r.world.performed == ["Open Mail", "Open Calendar"])
    }
    @Test func theExamplesNameNoRealApp() {
        for c in [true, false] {
            #expect(!Prompt.system(compact: c).contains("Safari"))
            #expect(!Prompt.format.contains("Safari"))
        }
    }
}

@Suite struct AppNameTests {
    @Test func invisibleCharactersAndSpellingDoNotMatter() {
        #expect(AppName.same("\u{200e}WhatsApp", "What’s App"))
        var c = ListenContext(); c.apps = ["whatsapp": "WhatsApp"]
        #expect(Grammar.match("open what's app", c) == [.openApp("WhatsApp")])
        var s = ScreenState(); s.app = "\u{200e}WhatsApp"
        #expect(s.shows("WhatsApp") && !s.shows("Safari") && !s.shows("What"))
    }
    @Test func onlyAPlainOpenRequestIsOver() {
        for r in ["open WhatsApp", "Okay, open WhatsApp.", "can you open up what's app please", "launch the WhatsApp app now"] { #expect(AppName.isAllOf(r, "WhatsApp"), "\(r)") }
        #expect(AppName.isAllOf("open chrome", "Google Chrome"))
        for r in ["open WhatsApp and text Bob", "open the last chat in WhatsApp", "open WhatsApp then Mail", "open WhatsApp settings", "open"] { #expect(!AppName.isAllOf(r, "WhatsApp"), "\(r)") }
    }
    @Test func aSecondAppNeedsAReason() {
        #expect(!AppName.wanted("Safari", in: "open WhatsApp and text Bob", browser: true))
        #expect(!AppName.wanted("Calendar", in: "open WhatsApp and text Bob", browser: false))
        #expect(AppName.wanted("Safari", in: "open notes and look up the weather", browser: true))
        #expect(AppName.wanted("Google Chrome", in: "copy this and put it in chrome", browser: true))
        #expect(AppName.wanted("Messages", in: "open photos and text the last one to Bob", browser: false))
        #expect(AppName.wanted("Trains", in: "open letters and then trains", browser: false))
    }
}
