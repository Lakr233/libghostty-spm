import CoreGraphics
@testable import GhosttyTerminal
import Testing

/// A scroll view 1996 points long at the bottom of the scrollback, under a finger that goes 34 points down.
struct TerminalScrollDragTests {
    private let maxOffset: CGFloat = 1996

    private func lift(
        _ drag: inout TerminalScrollDrag, from offset: CGFloat = 1996, travel: CGFloat = 34, landing target: CGFloat? = nil,
    ) -> [CGFloat]? {
        drag.takeLostTravel(travel, from: offset, landing: target ?? offset, maxOffset: maxOffset).map { [$0.offset, $0.target] }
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

    @Test func `At an end, a drag past it moves nothing`() {
        for (offset, travel) in [(0, 34), (1996, -34), (1000, 0)] as [(CGFloat, CGFloat)] {
            var drag = TerminalScrollDrag()
            drag.began()
            #expect(lift(&drag, from: offset, travel: travel) == nil)
        }
    }
}
