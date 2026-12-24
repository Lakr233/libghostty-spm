import CoreGraphics

/// What a touch pan scrolls at each report of its recognizer.
///
/// Touches that reach a busy main thread late arrive merged, and a whole drag can be reported as `.began` and
/// `.ended` alone: what those two carry has to scroll too, or the drag is lost.
///
/// Travel that iOS keeps from the recognizer is not here to scroll. When SpringBoard does not answer, iOS holds an
/// app's gestures for up to 0.75 s, and `.began` then comes with a translation of zero however far the finger went.
enum TerminalTouchPanTravel {
    enum Report {
        case began
        case changed
        case ended
    }

    /// The part of `translation`, counted since it was last zeroed, to scroll now and take off the recognizer.
    static func taken(_ translation: CGPoint, at report: Report) -> CGPoint? {
        switch report {
        case .changed: translation
        case .began, .ended: translation == .zero ? nil : translation
        }
    }
}
