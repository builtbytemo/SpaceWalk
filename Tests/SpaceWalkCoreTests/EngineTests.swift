import Foundation
import Testing
@testable import SpaceWalkCore

@MainActor @Suite(.serialized) struct EngineTests {
    /// Behaves like a sensible model for the train form.
    static func trains(_ u: String, _ n: Int) -> [String] {
        let said = u.components(separatedBy: "USER (").last!
        let done = u.components(separatedBy: "ALREADY DONE").dropFirst().first ?? ""
        var out: [String] = []
        let day = said.contains("Saturday") ? "2026-12-26" : "2026-12-25"
        if said.contains("Paris"), !done.contains("Type “Paris”") { out.append(#"{"do":"type","target":"e1","text":"Paris"}"#) }
        if said.contains("Lyon"), !done.contains("Type “Lyon”") { out.append(#"{"do":"type","target":"e2","text":"Lyon"}"#) }
        if said.contains("Friday"), !done.contains("Type “\(day)”") { out.append(#"{"do":"type","target":"e3","text":"\#(day)","replace":true}"#) }
        if said.hasPrefix("unfinished") { return out + [#"{"do":"listen"}"#] }
        return out + [#"{"do":"click","target":"e4"}"#, #"{"do":"done","say":"The first direct train is at 07:04.","expect":"07:04 direct \#(day)"}"#]
    }

    @Test func trainRequestActsMidSentenceAndFollowsTheCorrection() async {
        let r = Rig(Self.trains)
        await r.speak("Open trains and")
        #expect(r.world.performed == ["Open Trains"], "opened while the user is still talking")
        await r.speak("look up trains from Paris to Lyon for Friday", gap: 260)
        await r.until { r.world.performed.contains("Type “Paris” in “From”") }
        #expect(r.finished.isEmpty)
        await r.speak("actually Saturday show me the earliest direct one", gap: 260)
        await r.quiet(1200)
        await r.until { !r.finished.isEmpty }
        #expect(r.finished.first?.0 == true)
        #expect(r.world.state.elements[2].value == "2026-12-26")
        #expect(r.world.performed.filter { $0 == "Open Trains" }.count == 1)
        #expect(r.world.performed.filter { $0.contains("Search trains") }.count == 1, "one search, for the corrected date")
        #expect(r.engine.gate.staleDispatches.isEmpty)
        #expect(!r.world.performed.contains { $0.contains("Buy") })
    }

    @Test func waitFreezesAtOnceAndContinueLooksAgain() async {
        let r = Rig { u, n in u.contains("says continue") ? [#"{"do":"done","say":"ok"}"#] : (1...8).map { #"{"do":"type","target":"e1","text":"\#($0)"}"# } }
        r.world.trains()
        r.world.delayMs = 15
        await r.speak("fill in the numbers please")
        await r.quiet(1000)
        await r.until { r.world.performed.count >= 2 }
        await r.speak("wait")
        let n = r.world.performed.count
        #expect(r.engine.phase == .paused(.asked))
        await r.breathe(120)
        #expect(r.world.performed.count == n, "nothing after the freeze")
        #expect(r.engine.gate.staleDispatches.isEmpty)
        await r.quiet(1000)
        #expect(r.engine.hasSuspendedTask)
        await r.speak("continue")
        await r.quiet(400)
        await r.until { !r.finished.isEmpty }
        #expect(r.planner.asked.last!.contains("Look at what is on screen now"))
        #expect(r.finished.first?.0 == true)
    }

    @Test func waitForSomethingIsNotAnOrderToStop() async {
        let r = Rig { _, _ in [#"{"do":"done","say":"ok"}"#] }
        await r.speak("wait")
        #expect(!r.engine.gate.isOpen)
        await r.speak("for the page to load")
        #expect(r.engine.gate.isOpen)
    }

    @Test func stopKillsQueuedWorkAndLateAnswers() async {
        let r = Rig { _, _ in (1...20).map { #"{"do":"type","target":"e1","text":"\#($0)"}"# } }
        r.world.trains()
        r.world.delayMs = 10
        r.planner.lineMs = 6
        await r.speak("type lots of numbers")
        await r.quiet(1000)
        await r.until { r.world.performed.count >= 2 }
        r.engine.stop()
        let n = r.world.performed.count
        await r.breathe(200)
        #expect(r.world.performed.count == n)
        #expect(r.engine.phase == .listening, "the session stays open")
        #expect(r.engine.gate.staleDispatches.isEmpty)
    }

    @Test func takeoverPausesUntilResumed() async {
        let r = Rig { u, _ in u.contains("continue from there") ? [#"{"do":"done","say":"ok"}"#] : (1...8).map { #"{"do":"type","target":"e1","text":"\#($0)"}"# } }
        r.world.trains(); r.world.delayMs = 15
        await r.speak("fill in the form now")
        await r.quiet(1000)
        await r.until { r.world.performed.count >= 1 }
        r.engine.gate.freeze()
        r.engine.freeze(.takeover)
        let n = r.world.performed.count
        await r.quiet(2000)
        #expect(r.world.performed.count == n)
        #expect(r.engine.phase == .paused(.takeover))
        r.engine.resume("The user took over for a moment.")
        await r.until { !r.finished.isEmpty }
        #expect(r.finished.first?.0 == true)
    }

    static func mail(_ u: String, _ n: Int) -> [String] {
        u.contains("Click “Send”") ? [#"{"do":"done","say":"Sent.","expect":"Message sent"}"#]
            : u.contains("Bob") && !u.contains("Type “bob") ? [#"{"do":"type","target":"e1","text":"bob@example.com","replace":true}"#, #"{"do":"click","target":"e3"}"#]
            : [#"{"do":"click","target":"e3"}"#]
    }

    @Test func sendWaitsForApprovalAndSilenceNeverApproves() async {
        let r = Rig(Self.mail)
        r.world.mail()
        await r.speak("send this message to Ann")
        await r.quiet(1200)
        await r.until { r.engine.approval != nil }
        #expect(r.engine.approval?.consequence == .send)
        #expect(r.engine.approval?.detail.contains("ann@example.com") == true)
        await r.quiet(20_000)
        #expect(r.world.sent.isEmpty)
        #expect(r.engine.approval != nil)
        await r.speak("yes send it")
        await r.quiet(400)
        await r.until { !r.finished.isEmpty }
        #expect(r.world.sent == ["ann@example.com: Hi"])
    }

    @Test func changedContentNeedsANewApproval() async {
        let r = Rig(Self.mail)
        r.world.mail()
        await r.speak("send this message to Ann")
        await r.quiet(1200)
        await r.until { r.engine.approval != nil }
        let old = r.engine.approval!
        r.world.state.elements[0].value = "mallory@example.com"
        r.engine.approve(old.id)
        await r.until { r.engine.approval != nil && r.engine.approval!.id != old.id }
        #expect(r.world.sent.isEmpty)
        #expect(r.engine.approval!.detail.contains("mallory@example.com"))
        r.engine.approve(old.id)
        await r.breathe(50)
        #expect(r.world.sent.isEmpty, "an old approval is worthless")
        r.engine.reject()
        await r.breathe(50)
        #expect(r.world.sent.isEmpty)
    }

    @Test func recipientCorrectionBeforeSending() async {
        let r = Rig(Self.mail)
        r.world.mail()
        await r.speak("send this message to Ann")
        await r.quiet(1200)
        await r.until { r.engine.approval != nil }
        await r.speak("no wait send it to Bob instead")
        await r.quiet(1200)
        await r.until { r.engine.approval?.detail.contains("bob@") == true }
        #expect(r.world.sent.isEmpty)
        r.engine.approve(r.engine.approval!.id)
        await r.until { !r.finished.isEmpty }
        #expect(r.world.sent == ["bob@example.com: Hi"])
    }

    @Test func connectionDropDuringSubmissionNeverSendsTwice() async {
        var dropped = false
        let r = Rig { u, _ in
            if u.contains("Click “Send”") { return [#"{"do":"done","say":"Sent.","expect":"Message sent"}"#] }
            if !dropped { dropped = true; return [#"{"do":"click","target":"e3"}"#, "DROP"] }
            return [#"{"do":"click","target":"e3"}"#]
        }
        r.planner.lineMs = 60
        r.world.mail()
        await r.speak("send this message to Ann")
        await r.quiet(1200)
        await r.until { r.engine.approval != nil }
        r.engine.approve(r.engine.approval!.id)
        for _ in 0..<600 where r.finished.isEmpty { await r.breathe(5) }
        #expect(r.world.sent.count == 1)
        #expect(r.finished.first?.0 == true)
    }

    @Test func rateLimitRetriesWithoutReplay() async {
        var calls = 0
        let r = Rig { u, _ in
            calls += 1
            if calls == 1 { return [#"{"do":"type","target":"e1","text":"Paris"}"#, #"{"do":"look"}"#] }
            if calls == 2 { throw ProviderFailure.rateLimited(retryAfter: 0.05) }
            return u.contains("Type “Paris”") ? [#"{"do":"done","say":"ok"}"#] : [#"{"do":"type","target":"e1","text":"Paris"}"#]
        }
        r.world.trains()
        await r.speak("type Paris in from")
        await r.quiet(1200)
        await r.until { !r.finished.isEmpty }
        #expect(r.world.performed.count == 1)
        #expect(r.finished.first?.0 == true)
    }

    @Test func badKeyFailsPlainlyWithNoSilentFallback() async {
        let r = Rig { _, _ in throw ProviderFailure.badKey("api.example.com") }
        await r.speak("do something clever now")
        await r.quiet(1200)
        await r.until { !r.finished.isEmpty }
        #expect(r.finished.first?.0 == false)
        #expect(r.planner.asked.count == 1)
        if case .disconnected = r.engine.phase {} else { Issue.record("should say it is disconnected") }
    }

    @Test func wrongWeekdayArithmeticIsRefused() async {
        let r = Rig { u, n in n < 3 ? [#"{"do":"type","target":"e3","text":"2026-12-20"}"#] : [#"{"do":"type","target":"e3","text":"2026-12-26"}"#, #"{"do":"done","say":"ok","expect":"2026-12-26"}"#] }
        r.world.trains()
        await r.speak("set the date to Saturday")
        await r.quiet(1200)
        await r.until { !r.finished.isEmpty }
        #expect(r.world.performed == ["Type “2026-12-26” in “Date”"])
        #expect(r.planner.asked.contains { $0.contains("which is 2026-12-26, not 2026-12-20") })
    }

    @Test func ambiguousDateAsksOnlyThat() async {
        let r = Rig { u, _ in [#"{"do":"type","target":"e1","text":"Paris"}"#, #"{"do":"type","target":"e3","text":"2027-01-01"}"#] }
        r.world.trains()
        await r.speak("trains from Paris for next Friday")
        await r.quiet(1200)
        await r.until { r.engine.question != nil }
        #expect(r.engine.question == "Do you mean Friday 25 December or Friday 1 January?")
        #expect(r.world.performed == ["Type “Paris” in “From”"])
    }

    @Test func falseDoneIsNotBelieved() async {
        let r = Rig { _, _ in [#"{"do":"done","say":"All done!","expect":"Message sent"}"#] }
        r.world.mail()
        await r.speak("tell me when it is sent")
        await r.quiet(1200)
        for _ in 0..<1500 where r.finished.isEmpty { await r.breathe(5) }
        #expect(r.finished.first?.0 == false)
        #expect(!r.said.contains("All done!"))
    }

    @Test func passwordsAreLeftToTheUser() async {
        let r = Rig { _, _ in [#"{"do":"type","target":"e9","text":"hunter2"}"#] }
        r.world.mail()
        await r.speak("fill in my password there")
        await r.quiet(1200)
        await r.until { r.engine.phase == .paused(.credentials) }
        #expect(r.world.performed.isEmpty)
    }

    @Test func repeatedFailureStopsAndNamesTheStep() async {
        let r = Rig { _, _ in [#"{"do":"click","target":"e4"}"#] }
        r.world.trains(); r.world.fail = ["Search trains"]
        await r.speak("search for the trains")
        await r.quiet(1200)
        await r.until { !r.finished.isEmpty }
        #expect(r.finished.first?.0 == false)
        #expect(r.finished.first?.1.contains("stuck") == true)
        #expect(r.planner.asked.count <= 4)
    }

    @Test func redirectWhileWorkingKeepsTheTask() async {
        let r = Rig { u, _ in u.contains("Marseille") ? [#"{"do":"type","target":"e2","text":"Marseille","replace":true}"#, #"{"do":"done","say":"ok","expect":"Marseille"}"#]
            : [#"{"do":"type","target":"e2","text":"Lyon"}"#, #"{"do":"wait","ms":100}"#, #"{"do":"look"}"#] }
        r.world.trains(); r.world.delayMs = 60
        await r.speak("fill in Lyon as destination")
        await r.quiet(1000)
        await r.until { !r.world.performed.isEmpty }
        r.engine.type("make that Marseille")
        await r.until { !r.finished.isEmpty }
        #expect(r.world.state.elements[1].value == "Marseille")
        #expect(r.planner.asked.last!.contains("fill in Lyon as destination. make that Marseille"))
    }

    @Test func endingClosesEverything() async {
        let r = Rig { _, _ in (1...20).map { #"{"do":"type","target":"e1","text":"\#($0)"}"# } }
        r.world.trains(); r.world.delayMs = 10
        await r.speak("type lots of numbers")
        await r.quiet(1000)
        await r.until { !r.world.performed.isEmpty }
        r.engine.end()
        let n = r.world.performed.count
        await r.breathe(150)
        #expect(r.world.performed.count == n)
        #expect(r.engine.phase == .off)
    }

    @Test func aRelativeMoveHappensOnce() async {
        // A weak model that never says it is done keeps asking for the same nudge.
        let r = Rig { _, _ in [#"{"do":"drag","target":"e7","dx":0,"dy":60}"#] }
        r.planner.compact = true
        r.world.trains()
        r.world.state.elements.append(Element(id: "e7", role: "group", label: "Legend"))
        await r.speak("move the legend down a bit")
        await r.quiet(1200)
        await r.until { !r.finished.isEmpty }
        #expect(r.world.performed == ["Move “Legend”"])
        #expect(r.finished.count == 1)
    }

    @Test func aNewDateKeepsTheOtherFields() async {
        let r = Rig { u, n in n == 1 ? [#"{"do":"type","target":"e1","text":"Paris"}"#, #"{"do":"listen"}"#] : [#"{"do":"listen"}"#] }
        r.world.trains()
        await r.speak("look up trains from Paris to Lyon for Friday")
        await r.until { !r.world.performed.isEmpty }
        await r.speak("actually")
        await r.quiet(300)
        await r.speak("Saturday and show me the earliest")
        await r.quiet(500)
        #expect(r.planner.requests.last?.words.contains("Saturday") == true)
        #expect(r.planner.requests.last?.handled == ["e1"])
    }

    @Test func aRevokedPermissionIsNamedAndNothingIsTried() async {
        let r = Rig { _, _ in [#"{"do":"click","target":"Search trains"}"#] }
        r.world.trains()
        r.world.state.hidden = ScreenState.noPermission
        await r.speak("search for trains")
        await r.quiet(1200)
        await r.until { !r.finished.isEmpty }
        #expect(r.world.performed.isEmpty && r.finished.last?.0 == false)
        #expect(r.finished.last?.1.contains("Accessibility") == true)
    }

    @Test func aPrivateAppIsNeverTypedIntoBlind() async {
        let r = Rig { _, _ in [#"{"do":"press","keys":["cmd","v"]}"#, #"{"do":"type","text":"hello"}"#] }
        r.world.trains()
        r.world.state.hidden = "Vault is on your private list"
        await r.speak("paste that and type hello")
        await r.quiet(1200)
        await r.until { !r.finished.isEmpty }
        #expect(r.world.performed.isEmpty && r.finished.last?.0 == false)
    }

    @Test func aPauseIsPlannedOnceAndSendingStillWaitsForTheEnd() async {
        let r = Rig { u, _ in u.contains("USER (finished)") ? [#"{"do":"click","target":"Send"}"#] : [#"{"do":"listen"}"#] }
        r.world.mail()
        await r.speak("send this letter")
        await r.quiet(500)
        await r.until { r.events.contains { $0.hasPrefix("plan finished") } }
        try? await Task.sleep(nanoseconds: 60_000_000)
        #expect(r.engine.approval == nil && r.world.performed.isEmpty)      // the turn is not over
        let asked = r.events.filter { $0.hasPrefix("plan") }.count
        await r.quiet(700)
        await r.until { r.engine.approval != nil }
        #expect(r.engine.approval != nil && r.events.filter { $0.hasPrefix("plan") }.count == asked)
    }
    @Test func moreWordsDropTheHeldStep() async {
        let r = Rig { u, _ in u.contains("ben@") ? [#"{"do":"listen"}"#] : [#"{"do":"click","target":"Send"}"#] }
        r.world.mail()
        await r.speak("send this letter")
        await r.quiet(500)
        await r.breathe(60)
        await r.speak("but to ben@example.test")
        await r.quiet(1300)
        await r.breathe(100)
        #expect(r.engine.approval == nil && r.world.performed.isEmpty)
    }

    @Test func aYesMeantForTheOldCardDoesNotCountForTheNewOne() async {
        let r = Rig { _, _ in [#"{"do":"click","target":"Send"}"#] }
        r.world.mail()
        await r.speak("send this letter")
        await r.quiet(1300)
        await r.until { r.engine.approval != nil }
        r.engine.voiceAt = r.clock + 100            // starts speaking right after the card appears
        r.clock += 400
        r.engine.voiceAt = r.clock
        r.engine.control(.approve)
        await r.breathe(80)
        #expect(r.world.performed.isEmpty && r.engine.approval != nil)
        r.clock += 1500
        r.engine.voiceAt = r.clock
        r.engine.control(.approve)
        await r.until { !r.world.performed.isEmpty }
        #expect(r.world.performed.count == 1)
    }
}
