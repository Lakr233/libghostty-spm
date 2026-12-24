import CoreGraphics
@testable import GhosttyTerminal
import Testing

/// The reports a touch pan's recognizer made of one drag, 44 points down and held before the lift: 34 once the
/// 10 it takes to recognize a pan are off.
struct TerminalTouchPanTravelTests {
    private typealias Report = TerminalTouchPanTravel.Report

    /// A report, and how far the finger went since the one before it.
    private typealias Drag = [(report: Report, moved: CGFloat)]

    private static let drag: CGFloat = 34

    /// Delivered as it happened, a report a frame or two.
    private static let prompt: [Drag] = [
        [
            (.began, 6.667), (.changed, 4.667), (.changed, 4.667), (.changed, 4.667), (.changed, 4.667),
            (.changed, 4), (.changed, 3.333), (.changed, 1.332), (.ended, 0),
        ],
        [(.began, 2), (.changed, 4.667), (.changed, 18.667), (.changed, 7.333), (.changed, 1.333), (.ended, 0)],
    ]

    /// Where the content is after each report. As a recognizer does, the translation counts up until it is zeroed.
    private func travelled(_ drag: Drag, taking rule: (CGPoint, Report) -> CGPoint?) -> [CGFloat] {
        var translation = CGPoint.zero
        var content: CGFloat = 0
        return drag.map { report, moved in
            translation.y += moved
            if let taken = rule(translation, report) {
                translation = .zero
                content += taken.y
            }
            return content
        }
    }

    @Test func `A drag that reached a busy main thread late, all at once, scrolls as far as the finger went`() {
        let late: Drag = [(.began, Self.drag), (.ended, 0)]
        #expect(travelled(late, taking: TerminalTouchPanTravel.taken) == [Self.drag, Self.drag])
    }

    @Test func `Travel merged into the lift scrolls`() {
        let late: Drag = [(.began, 2), (.ended, 32)]
        #expect(travelled(late, taking: TerminalTouchPanTravel.taken).last == Self.drag)
    }

    @Test func `A drag delivered as it happened is where it was at every change and at the lift`() throws {
        for drag in Self.prompt {
            let content = travelled(drag, taking: TerminalTouchPanTravel.taken)
            let changesOnly = travelled(drag) { $1 == .changed ? $0 : nil }
            for (index, step) in drag.enumerated() where step.report != .began {
                #expect(abs(content[index] - changesOnly[index]) < 0.001)
            }
            // Recognized a frame earlier than its first change, by what the finger moved since, never the 10 points.
            #expect(try #require(content.first) < 10)
            #expect(try abs(#require(content.last) - Self.drag) < 0.01)
        }
    }

    @Test func `A lift with nothing left over scrolls nothing, so it adds no event`() {
        #expect(TerminalTouchPanTravel.taken(.zero, at: .began) == nil)
        #expect(TerminalTouchPanTravel.taken(.zero, at: .ended) == nil)
    }
}
