import CoreGraphics

/// A finger's drag of the system scroll view, and whether anything moved the scroll view during it.
///
/// iOS holds a drag until SpringBoard lets the touch through, for 0.75 s at most. After the full 0.75 s UIKit begins the
/// drag with no translation and leaves the content offset where it was to the end, however far the finger still goes;
/// a drag that arrived as one move and the lift has done the same, and so has one whose finger had stopped before a busy
/// main thread got to it. The travel is then still to be scrolled, once.
struct TerminalScrollDrag: Equatable {
    private var isLost = false
    private var isLate = false

    /// `late` when UIKit's translation leaves out what the finger did before; see `TerminalTouchPanTravel`.
    mutating func began(late: Bool = false) {
        isLost = true
        isLate = late
    }

    /// The scroll view moved, by UIKit or by what `takeLostTravel` returned.
    mutating func scrolled() {
        isLost = false
    }

    /// Where a drag that moved nothing takes the scroll view at the lift, and where it then lands, both inside
    /// `0 ... maxOffset`; nil when there is nothing to make up for. A late drag goes by `fingerTravel`, the finger's way
    /// since it landed, in place of `translation`, never by both; pass nil when it is not one finger's.
    mutating func takeLostTravel(
        _ translation: CGFloat,
        fingerTravel: CGPoint?,
        from offset: CGFloat,
        landing target: CGFloat,
        maxOffset: CGFloat,
    ) -> (offset: CGFloat, target: CGFloat)? {
        guard isLost else { return nil }
        isLost = false
        let travel = isLate ? fingerTravel.map { TerminalTouchPanTravel.recognized($0).y } ?? translation : translation
        let dragged = min(max(0, offset - travel), maxOffset)
        guard dragged != offset else { return nil }
        return (dragged, min(max(0, target + dragged - offset), maxOffset))
    }
}
