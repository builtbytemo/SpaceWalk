import Foundation
import Testing
@testable import SpaceWalkCore

@MainActor @Suite(.serialized) struct DepthProbe {
 @Test func combinedChunk() throws {
  let event:[String:Any] = ["usage":["completion_tokens":2],"choices":[["delta":["content":"hello"]]]]
  #expect(try HTTPPlanner.parse(.compatible,event) == .event(.text("hello")))
 }
 @Test func truncatedCompletion() {
  #expect(!HTTPPlanner.finishes(.compatible,["choices":[["finish_reason":"length"]]]))
 }
 @Test func ports() {
  let a = Endpoint(.compatible,baseURL:"http://localhost:7111")
  let b = Endpoint(.compatible,baseURL:"http://localhost:7222")
  #expect(a.keyAccount != b.keyAccount)
 }
 @Test func privacy() {
  var p = Profile(id:"a",name:"a",planner:Endpoint(.apple))
  p.fallback = Endpoint(.openai,vision:true)
  #expect(p.flows.contains { $0.what == "Screenshots" && $0.to.contains("api.openai.com") })
 }
 @Test func disabled() async {
  let r = Rig { _,_ in [#"{"do":"click","target":"Search trains"}"#,#"{"do":"done"}"#] }
  r.world.trains(); r.world.state.elements[3].enabled = false
  r.engine.type("Find available departures")
  await r.until { !r.finished.isEmpty }
  #expect(r.world.performed.isEmpty)
 }
 @Test func sameNameDifferentPID() {
  var a = ScreenState(); a.pid = 12
  var b = a; b.pid = 14
  #expect(a.fingerprint != b.fingerprint)
 }
 @Test func boolPoint() {
  let target:[NSNumber] = [true,false]
  #expect(throws: ActionError.self) { try ActionParser.parse(["do":"click","target":target]) }
 }
 @Test func singleFieldMismatch() {
  var s = ScreenState()
  s.elements = [Element(id:"e1",role:"textfield",label:"Reference",value:"York"),Element(id:"e2",role:"button",label:"Yorkshire")]
  guard case .one(let e) = s.resolve(label:"York") else { return }
  #expect(e.id != "e2")
 }
 @Test func namedYear() {
  let cal = Calendar(identifier:.gregorian)
  let ref = cal.date(from:DateComponents(year:2026,month:12,day:23))!
  #expect(Dates.current(in:"January 7, 2029",today:ref,calendar:cal)?.iso == "2029-01-07")
 }
 @Test func impossibleDay() {
  #expect(Dates.current(in:"2027-02-30") == nil)
 }
 @Test func leapDay() {
  let cal = Calendar(identifier:.gregorian)
  let ref = cal.date(from:DateComponents(year:2024,month:3,day:2))!
  #expect(Dates.current(in:"February 29",today:ref,calendar:cal)?.iso != "2025-03-01")
 }
 @Test func collision() {
  let a = Endpoint(.openai,baseURL:"https://a.example.invalid")
  let b = Endpoint(.openai,baseURL:"https://b.example.invalid")
  #expect(a.keyAccount != b.keyAccount)
 }
 @Test func geminiStop() throws {
  let event:[String:Any] = ["candidates":[["finishReason":"MAX_TOKENS","content":["parts":[["text":"partial"]]]]]]
  #expect(throws: ProviderFailure.self) { try HTTPPlanner.parse(.gemini,event) }
 }
 @Test func geminiUsage() throws {
  let event:[String:Any] = ["usageMetadata":["promptTokenCount":30,"candidatesTokenCount":5]]
  #expect(try HTTPPlanner.parse(.gemini,event) == .event(.usage(input:30,output:5,costUSD:nil)))
 }
 @Test func latency() {
  for n in [40,160,600] {
   var s = ScreenState()
   s.elements = (1...n).map { Element(id:"e"+String($0),role:"button",label:"Project "+String($0)) }
   var i = Prompt.Input(); i.screen = s; i.request = "Choose the correct project"
   var x=[Double](), y=[Double](), size=0
   for _ in 0..<51 {
    let t=Clock.ms(); size = Prompt.user(i,compact:false).utf8.count; x.append(Clock.ms()-t)
    let u=Clock.ms(); _ = s.resolve(label:"Nonexistent"); y.append(Clock.ms()-u)
   }
   print("PROFILE",n,size,x.sorted()[25],x.sorted()[48],y.sorted()[25],y.sorted()[48])
  }
 }
}

@Suite struct ReleaseBoundaryTests {
    @Test func extremes() throws {
        #expect(throws: ActionError.self) { try ActionParser.parse(["do":"click","target":"e1","count":1e100]) }
        #expect(try ActionParser.parse(["do":"wait","ms":1e100]) == .wait(ms:8000,until:nil))
        let screen = CGRect(x:-200,y:10,width:120,height:80)
        #expect(WidgetPlace.inside(CGRect(x:5,y:5,width:220,height:160), screen) == screen)
    }

    @Test func modelAndOriginChanges() {
        var e = Endpoint(.openai)
        e.baseURL = "https://API.OPENAI.COM:443/v1"
        #expect(e.keyAccount == "openai")
        e.baseURL = "https://api.openai.com:8443/v1"
        #expect(e.keyAccount != "openai")
        #expect(e.account(in: "a") != e.account(in: "b"))
        e.model = UUID().uuidString
        #expect(e.priceIn == nil && e.priceOut == nil)
    }
}
