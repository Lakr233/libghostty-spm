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

    /// A pan's first report, down the screen: its translation, the finger's way since it landed, and how long before the
    /// report it had gone 10 points.
    private func untold(
        _ translation: CGFloat,
        _ finger: CGFloat,
        _ delay: Double,
        along way: CGPoint = CGPoint(x: 0, y: 1),
    ) -> CGPoint {
        TerminalTouchPanTravel.untold(
            by: CGPoint(x: way.x * translation, y: way.y * translation),
            of: CGPoint(x: way.x * finger, y: way.y * finger),
            delay: delay,
        )
    }

    @Test func `A pan that began once the finger had stopped is short of all but the recognition distance`() {
        #expect(untold(0, 96, 1.636) == CGPoint(x: 0, y: 86))
        #expect(untold(0, -96, 1.636) == CGPoint(x: 0, y: -86))
    }

    @Test func `A pan SpringBoard let through late is short of what the finger had done by then`() {
        #expect(untold(0, 36.5, 0.507) == CGPoint(x: 0, y: 26.5))
    }

    @Test func `A late pan that tells of the whole way is short of nothing`() {
        #expect(untold(86, 96, 1.635) == .zero)
        #expect(untold(0.5, 10.5, 1.646) == .zero)
        #expect(untold(0, 6, 1.6) == .zero)
    }

    @Test func `A pan that began on time is left as it is, however fast the finger`() {
        #expect(untold(2, 12, 0.012) == .zero)
        #expect(untold(0, 16.5, 0.054) == .zero)
        #expect(untold(0, -21.5, 0.041) == .zero)
        #expect(untold(0, 38, 0.054) == .zero)
    }

    @Test func `A pan never scrolls further than its finger went, late or not`() {
        for finger in stride(from: CGFloat(-400), through: 400, by: 12.5) {
            for told in stride(from: CGFloat(0), through: 1, by: 0.125) {
                let translation = finger * told
                for delay in [0, 0.05, 0.21, 0.5, 2] {
                    let scrolled = translation + untold(translation, finger, delay).y
                    #expect(abs(scrolled) <= max(abs(translation), abs(finger) - 10) + 0.001)
                    #expect(scrolled * finger >= 0)
                }
            }
        }
    }

    @Test func `What a late pan leaves out goes the finger's way`() {
        let step = untold(0, 96, 1.6, along: CGPoint(x: 0.6, y: 0.8))
        #expect(abs(step.x - 0.6 * 86) < 0.001)
        #expect(abs(step.y - 0.8 * 86) < 0.001)
    }
}
