import Testing
@testable import SpaceWalkCore
@MainActor @Suite(.serialized) struct AuditProbe {
 @Test func tutorial() async {
  let r = Rig { _,_ in [#"{"do":"answer","text":"Click the button yourself."}"#] }
  r.engine.type("Minimize this window for me")
  await r.until { !r.finished.isEmpty }
  #expect(r.finished.first?.0 != true || !r.world.performed.isEmpty)
 }
 @Test func unrelatedProof() async {
  let r = Rig { _,_ in [#"{"do":"already","say":"Done","expect":"Finder"}"#] }
  r.engine.type("Make a new folder called Tuesday")
  await r.until { !r.finished.isEmpty }
  #expect(r.finished.first?.0 != true)
 }
 @Test func duplicateShortcut() async {
  let r = Rig { _,_ in [#"{"do":"press","keys":"cmd+m"}"#,#"{"do":"press","keys":"cmd+m"}"#,#"{"do":"done"}"#] }
  r.engine.type("Minimize this window once")
  await r.until { !r.finished.isEmpty }
  #expect(r.world.performed.count == 1)
 }
 @Test func stopOnPreview() async {
  let r = Rig { _,_ in [#"{"do":"done"}"#] }
  r.engine.control(.freeze)
  r.engine.hear("stop", final:true)
  await r.quiet(1300)
  #expect(r.engine.phase == .listening)
 }
 @Test func unrelatedAction() async {
  let r = Rig { _,_ in [#"{"do":"open_app","name":"Safari"}"#,#"{"do":"done"}"#] }
  r.engine.type("Minimize this window for me")
  await r.until { !r.finished.isEmpty }
  #expect(r.world.performed.isEmpty)
 }

 @Test func changedDialog() {
  let r = Rig { _,_ in [] }
  r.world.mail()
  let before = r.world.state.fingerprint
  r.world.state.elements[2].dialog = "Different recipient and amount"
  #expect(before != r.world.state.fingerprint)
 }
 @Test func newSessionResetsUsage() async {
  let r = Rig { _,_ in [] }
  r.engine.planner = Meter()
  r.engine.type("What do you see?")
  await r.until { !r.finished.isEmpty }
  #expect(r.engine.tokens.input == 20)
  r.engine.end()
  r.engine.begin()
  #expect(r.engine.tokens.input == 0)
 }
 @Test func unrelatedProofAfterFailure() async {
  let r = Rig { _,n in n == 1 ? [#"{"do":"press","keys":"cmd+f"}"#, #"{"do":"click","target":"e66"}"#] : [#"{"do":"done","say":"Done"}"#] }
  r.engine.type("Find and click the entry named Alice")
  await r.until { !r.finished.isEmpty }
  #expect(r.finished.first?.0 != true)
 }
}
struct Meter: PlannerModel {
 let name="meter", sees=false, compact=false
 func stream(_ r: PlanRequest) -> AsyncThrowingStream<PlanEvent, Error> {
  AsyncThrowingStream { c in
   c.yield(.usage(input:20,output:1,costUSD:0.01))
   c.yield(.text(#"{"do":"answer","text":"Finder"}"#))
   c.finish()
  }
 }
}
