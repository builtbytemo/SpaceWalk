import Testing
@testable import SpaceWalkCore

@MainActor @Suite(.serialized) struct ExecutionTests {
    @Test func explanationInsteadOfActionGetsOneFreshPlan() async {
        for (phrase, action, effect) in [
            ("Put this document away for now", #"{"do":"press","keys":"cmd+m"}"#, "Press cmd+m"),
            ("Could you bring up the print options?", #"{"do":"menu","path":["File","Print…"]}"#, "Choose File › Print…"),
            ("Close machine control", #"{"do":"press","keys":"escape"}"#, "Press escape")
        ] {
            let r = Rig { _, n in
                n == 1 ? [#"{"do":"say","text":"Here is how to do that"}"#, #"{"do":"done","say":"Follow these instructions"}"#]
                       : [action, #"{"do":"done","say":"Finished"}"#]
            }
            r.engine.type(phrase)
            await r.until { !r.finished.isEmpty }
            #expect(r.planner.asked.first?.contains("USER (finished)") == true)
            #expect(r.planner.asked.count == 2)
            #expect(r.planner.asked.last?.contains("No action completed") == true)
            #expect(r.world.performed == [effect])
            #expect(r.finished.first?.0 == true)
            #expect(r.said.count == 1 && !r.said.contains("Follow these instructions"))
        }
    }

    @Test func spokenRequestDoesNotCountAClaimAsSuccess() async {
        let r = Rig { _, _ in [#"{"do":"done","say":"Finished"}"#] }
        r.engine.hear("Put this document away for now", final: true)
        await r.quiet(1500)
        await r.until { !r.finished.isEmpty }
        #expect(r.finished.first?.0 == false)
        #expect(r.planner.asked.count == 2)
        #expect(r.world.performed.isEmpty && r.said.isEmpty)
    }

    @Test func guidanceAndObstaclesRemainDistinct() async {
        let q = Rig { _, _ in [#"{"do":"answer","text":"Use the File menu."}"#] }
        q.engine.type("How can I print this?")
        await q.until { !q.finished.isEmpty }
        #expect(q.said == ["Use the File menu."])
        #expect(q.world.performed.isEmpty && q.planner.asked.count == 1)
        let b = Rig { _, _ in [#"{"do":"blocked","reason":"There is no active document."}"#] }
        b.engine.type("Make this document a PDF")
        await b.until { !b.finished.isEmpty }
        #expect(b.finished.first?.0 == false)
        #expect(b.finished.first?.1 == "There is no active document.")
        #expect(b.world.performed.isEmpty && b.planner.asked.count == 1)
    }

    @Test func replanningStillRequiresApproval() async {
        let r = Rig { _, n in
            n == 1 ? [#"{"do":"say","text":"Click Send."}"#] : [#"{"do":"click","target":"e3"}"#]
        }
        r.world.mail()
        r.engine.type("Send the draft to Ann")
        await r.until { r.engine.approval != nil }
        #expect(r.engine.approval?.consequence == .send)
        #expect(r.world.sent.isEmpty)
        r.engine.stop()
    }

    @Test func missingProofDoesNotReplayShortcuts() async {
        for terminal in [#"{"do":"look"}"#, #"{"do":"done","say":"Visible","expect":"Missing panel"}"#] {
            let r = Rig { _, _ in [#"{"do":"press","keys":"cmd+f"}"#, terminal] }
            r.engine.type("Bring up the find panel")
            await r.until { !r.finished.isEmpty }
            #expect(r.finished.first?.0 == false)
            #expect(r.world.performed == ["Press cmd+f"])
        }
    }

    @Test func existingStateNeedsScreenEvidence() async {
        for visible in [true, false] {
            let r = Rig { _, _ in [#"{"do":"already","say":"Already there","expect":"Trains"}"#] }
            if visible { r.world.trains() }
            r.engine.type("Bring the train schedule to the front")
            await r.until { !r.finished.isEmpty }
            #expect(r.finished.first?.0 == visible)
            #expect(r.world.performed.isEmpty)
        }
    }
}
