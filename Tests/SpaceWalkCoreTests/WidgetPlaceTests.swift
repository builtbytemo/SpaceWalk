import CoreGraphics
import Testing
@testable import SpaceWalkCore

@Suite struct WidgetPlaceTests {
    let big = CGRect(x: 0, y: 60, width: 1600, height: 900), side = CGRect(x: 1600, y: 0, width: 1000, height: 700)
    @Test func theSameSpotOnAnyDisplay() {
        let f = CGRect(x: 1200, y: 500, width: 240, height: 36), p = WidgetPlace(of: f, on: big)
        #expect(abs(p.topCentre(on: big).x - f.midX) < 0.01 && abs(p.topCentre(on: big).y - f.maxY) < 0.01)
        #expect(side.contains(p.topCentre(on: side)))
        #expect(WidgetPlace(saved: p.saved) == p)
    }
    @Test func neverOutOfReach() {
        for o in [CGPoint(x: -500, y: 9000), CGPoint(x: 9000, y: -500), CGPoint(x: 100, y: 100)] {
            #expect(big.contains(WidgetPlace.inside(CGRect(origin: o, size: CGSize(width: 240, height: 36)), big)))
        }
    }
    @Test func nonsenseIsNotAPlace() {
        #expect(WidgetPlace(saved: nil) == nil && WidgetPlace(saved: [1]) == nil && WidgetPlace(saved: [.nan, 0]) == nil && WidgetPlace(saved: [3, 0]) == nil)
    }
}
