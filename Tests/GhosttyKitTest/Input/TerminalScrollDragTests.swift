import CoreGraphics
@testable import GhosttyTerminal
import Testing

/// A scroll view 1996 points long at the bottom of the scrollback, under a finger that goes 34 points down.
struct TerminalScrollDragTests {
    private let maxOffset: CGFloat = 1996

    private func lift(
        _ drag: inout TerminalScrollDrag, from offset: CGFloat = 1996, travel: CGFloat = 34, landing target: CGFloat? = nil,
    ) -> [CGFloat]? {
        drag.takeLostTravel(travel, fingerTravel: nil, from: offset, landing: target ?? offset, maxOffset: maxOffset)
            .map { [$0.offset, $0.target] }
    }

    @Test func `A drag that began and ended without moving goes as far as the finger, once`() {
        var drag = TerminalScrollDrag()
        drag.began()
        #expect(lift(&drag) == [1962, 1962])
        #expect(lift(&drag, from: 1962) == nil)
    }

    @Test func `A drag the scroll view followed is left alone`() {
        var drag = TerminalScrollDrag()
        drag.began()
        drag.scrolled()
        drag.scrolled()
        #expect(lift(&drag, from: 1962) == nil)
    }

    @Test func `Every drag starts over`() {
        var drag = TerminalScrollDrag()
        drag.began()
        drag.scrolled()
        #expect(lift(&drag, from: 1962) == nil)
        drag.began()
        #expect(lift(&drag, from: 1962) == [1928, 1928])
        drag.began()
        #expect(lift(&drag, from: 1928) == [1894, 1894])
    }

    @Test func `A lift with no drag moves nothing`() {
        var drag = TerminalScrollDrag()
        #expect(lift(&drag) == nil)
        drag.scrolled()
        #expect(lift(&drag) == nil)
    }

    @Test func `The landing place moves as far as the content did`() {
        var drag = TerminalScrollDrag()
        drag.began()
        #expect(lift(&drag, from: 1000, landing: 700) == [966, 666])
    }

    @Test func `Neither leaves the scrollback`() {
        for (offset, travel, target, expected) in [
            (20, 34, 10, [0, 0]), (1980, -34, 1990, [1996, 1996]), (100, 34, 20, [66, 0]),
        ] as [(CGFloat, CGFloat, CGFloat, [CGFloat])] {
            var drag = TerminalScrollDrag()
            drag.began()
            #expect(lift(&drag, from: offset, travel: travel, landing: target) == expected)
        }
    }

    /// Down the screen: what UIKit told of the drag by the lift, and the finger's own way.
    private func lateLift(_ translation: CGFloat, finger: CGFloat?, from offset: CGFloat = 1000) -> CGFloat? {
        var drag = TerminalScrollDrag()
        drag.began(late: true)
        let travel = finger.map { CGPoint(x: 0, y: $0) }
        return drag.takeLostTravel(translation, fingerTravel: travel, from: offset, landing: offset, maxOffset: maxOffset)?
            .offset
    }

    @Test func `A drag that began once the finger had stopped goes as far as the finger, less the recognition distance`() {
        #expect(lateLift(0, finger: 96) == 914)
        #expect(lateLift(0, finger: -96) == 1086)
    }

    @Test func `A drag SpringBoard held for a while makes up for that while too, and counts nothing twice`() {
        // 97 points, 35.7 of them before SpringBoard let the touch through; UIKit told of the other 61.3.
        #expect(lateLift(61.3, finger: 97) == 913)
        #expect(lateLift(86, finger: 96) == 914)
    }

    @Test func `A late drag back to where the finger landed moves nothing`() {
        #expect(lateLift(-50, finger: 0) == nil)
        #expect(lateLift(-45, finger: 5) == nil)
    }

    @Test func `A late drag never goes further than the finger did, nor out of the scrollback`() {
        for finger in stride(from: CGFloat(-400), through: 400, by: 12.5) {
            for translation in stride(from: CGFloat(-400), through: 400, by: 50) {
                for offset in [0, 5, 1000, 1990, 1996] as [CGFloat] {
                    let moved = offset - (lateLift(translation, finger: finger, from: offset) ?? offset)
                    #expect(abs(moved) <= max(0, abs(finger) - 10) + 0.001)
                    #expect(moved * finger >= 0)
                    #expect((0 ... maxOffset).contains(offset - moved))
                }
            }
        }
    }

    @Test func `A late drag the scroll view followed is left alone`() {
        var drag = TerminalScrollDrag()
        drag.began(late: true)
        drag.scrolled()
        let finger = CGPoint(x: 0, y: 97)
        #expect(drag.takeLostTravel(61, fingerTravel: finger, from: 900, landing: 900, maxOffset: maxOffset) == nil)
    }

    @Test func `A drag on time, or of more fingers than one, goes by the translation`() {
        var drag = TerminalScrollDrag()
        drag.began()
        // 38 points of a flick, 28 of which UIKit leaves out.
        let finger = CGPoint(x: 0, y: 38)
        #expect(drag.takeLostTravel(0, fingerTravel: finger, from: 900, landing: 900, maxOffset: maxOffset) == nil)
        #expect(lateLift(34, finger: nil) == 966)
    }

    @Test func `At an end, a drag past it moves nothing`() {
        for (offset, travel) in [(0, 34), (1996, -34), (1000, 0)] as [(CGFloat, CGFloat)] {
            var drag = TerminalScrollDrag()
            drag.began()
            #expect(lift(&drag, from: offset, travel: travel) == nil)
        }
    }
}
