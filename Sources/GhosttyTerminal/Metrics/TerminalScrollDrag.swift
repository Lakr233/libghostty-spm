import CoreGraphics

/// A finger's drag of the system scroll view, and whether anything moved the scroll view during it.
///
/// A drag that reaches a busy main thread late can arrive as one move and the lift. UIKit then begins and ends it with
/// the content offset where it was, and the finger's travel is still to be scrolled, once.
struct TerminalScrollDrag: Equatable {
    private var isLost = false

    mutating func began() {
        isLost = true
    }

    /// The scroll view moved, by UIKit or by what `takeLostTravel` returned.
    mutating func scrolled() {
        isLost = false
    }

    /// Where a drag that moved nothing takes the scroll view at the lift, and where it then lands, both inside
    /// `0 ... maxOffset`; nil when there is nothing to make up for.
    mutating func takeLostTravel(
        _ travel: CGFloat,
        from offset: CGFloat,
        landing target: CGFloat,
        maxOffset: CGFloat,
    ) -> (offset: CGFloat, target: CGFloat)? {
        guard isLost else { return nil }
        isLost = false
        let dragged = min(max(0, offset - travel), maxOffset)
        guard dragged != offset else { return nil }
        return (dragged, min(max(0, target + dragged - offset), maxOffset))
    }
}
